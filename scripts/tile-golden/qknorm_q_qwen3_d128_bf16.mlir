cuda_tile.module @m {
  entry @qknorm_q_qwen3_d128_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %2 = make_tensor_view %1, shape = [4, 32, 128], strides = [4096, 128, 1] : tensor_view<4x32x128xbf16, strides=[4096, 128, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(1x1x128), padding_value = zero, tensor_view<4x32x128xbf16, strides=[4096, 128, 1]>, dim_map=[0, 1, 2]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11, %12 = get_tile_block_id : tile<i32>
    %13, %14 = load_view_tko weak %3[%4, %8, %12] token=%0 : partition_view<tile=(1x1x128), padding_value = zero, tensor_view<4x32x128xbf16, strides=[4096, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x128xbf16>, token
    %15 = reshape %13 : tile<1x1x128xbf16> -> tile<1x128xbf16>
    %16 = ftof %15 rounding<nearest_even> : tile<1x128xbf16> -> tile<1x128xf32>
    %17 = constant <i32: 0> : tile<i32>
    %18 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %19 = offset %18, %17 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %20 = make_tensor_view %19, shape = [1, 128], strides = [128, 1] : tensor_view<1x128xf32, strides=[128, 1]>
    %21 = make_partition_view %20 : partition_view<tile=(1x128), padding_value = zero, tensor_view<1x128xf32, strides=[128, 1]>, dim_map=[0, 1]>
    %22, %23 = load_view_tko weak %21[%17, %17] token=%0 : partition_view<tile=(1x128), padding_value = zero, tensor_view<1x128xf32, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x128xf32>, token
    %24 = assume div_by<16>, %arg3 : tile<ptr<i32>>
    %25 = make_tensor_view %24, shape = [4], strides = [1] : tensor_view<4xi32, strides=[1]>
    %26 = make_partition_view %25 : partition_view<tile=(1), padding_value = zero, tensor_view<4xi32, strides=[1]>, dim_map=[0]>
    %27, %28 = load_view_tko weak %26[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<4xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %29 = reshape %27 : tile<1xi32> -> tile<i32>
    %30 = constant <i32: 255> : tile<i32>
    %31 = mini %29, %30 signed : tile<i32>
    %32 = constant <i32: 0> : tile<i32>
    %33 = maxi %32, %31 signed : tile<i32>
    %34 = constant <i32: 0> : tile<i32>
    %35 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %36 = offset %35, %34 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %37 = make_tensor_view %36, shape = [256, 128], strides = [128, 1] : tensor_view<256x128xf32, strides=[128, 1]>
    %38 = make_partition_view %37 : partition_view<tile=(1x64), padding_value = zero, tensor_view<256x128xf32, strides=[128, 1]>, dim_map=[0, 1]>
    %39, %40 = load_view_tko weak %38[%33, %34] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<256x128xf32, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xf32>, token
    %41 = constant <i32: 1> : tile<i32>
    %42, %43 = load_view_tko weak %38[%33, %41] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<256x128xf32, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xf32>, token
    %44 = mulf %16, %16 rounding<nearest_even> : tile<1x128xf32>
    %45 = reduce %44 dim=1 identities=[0.0 : f32] : tile<1x128xf32> -> tile<1xf32> (%46: tile<f32>, %47: tile<f32>) {
      %48 = addf %46, %47 rounding<nearest_even> : tile<f32>
      yield %48 : tile<f32>
    }
    %49 = reshape %45 : tile<1xf32> -> tile<1x1xf32>
    %50 = constant <f32: 0.0078125> : tile<1x1xf32>
    %51 = mulf %49, %50 rounding<nearest_even> : tile<1x1xf32>
    %52 = constant <f32: 9.999999974752427E-7> : tile<1x1xf32>
    %53 = addf %51, %52 rounding<nearest_even> : tile<1x1xf32>
    %54 = rsqrt %53 : tile<1x1xf32>
    %55 = constant <f32: 0.0> : tile<1x128xf32>
    %56 = addf %22, %55 rounding<nearest_even> : tile<1x128xf32>
    %57 = broadcast %54 : tile<1x1xf32> -> tile<1x128xf32>
    %58 = mulf %16, %57 rounding<nearest_even> : tile<1x128xf32>
    %59 = mulf %58, %56 rounding<nearest_even> : tile<1x128xf32>
    %60 = constant <i32: 0> : tile<i32>
    %61 = extract %59[%60, %60] : tile<1x128xf32> -> tile<1x64xf32>
    %62 = constant <i32: 1> : tile<i32>
    %63 = extract %59[%60, %62] : tile<1x128xf32> -> tile<1x64xf32>
    %64 = mulf %61, %39 rounding<nearest_even> : tile<1x64xf32>
    %65 = mulf %63, %42 rounding<nearest_even> : tile<1x64xf32>
    %66 = subf %64, %65 rounding<nearest_even> : tile<1x64xf32>
    %67 = mulf %63, %39 rounding<nearest_even> : tile<1x64xf32>
    %68 = mulf %61, %42 rounding<nearest_even> : tile<1x64xf32>
    %69 = addf %67, %68 rounding<nearest_even> : tile<1x64xf32>
    %70 = cat %66, %69 dim = 1 : tile<1x64xf32>, tile<1x64xf32> -> tile<1x128xf32>
    %71 = ftof %70 rounding<nearest_even> : tile<1x128xf32> -> tile<1x128xbf16>
    %72 = reshape %71 : tile<1x128xbf16> -> tile<1x1x128xbf16>
    %73 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %74 = make_tensor_view %73, shape = [4, 32, 128], strides = [4096, 128, 1] : tensor_view<4x32x128xbf16, strides=[4096, 128, 1]>
    %75 = make_partition_view %74 : partition_view<tile=(1x1x128), padding_value = zero, tensor_view<4x32x128xbf16, strides=[4096, 128, 1]>, dim_map=[0, 1, 2]>
    %76 = store_view_tko weak %72, %75[%4, %8, %12] token=%0 : tile<1x1x128xbf16>, partition_view<tile=(1x1x128), padding_value = zero, tensor_view<4x32x128xbf16, strides=[4096, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
