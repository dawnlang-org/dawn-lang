cuda_tile.module @m {
  entry @swiglu_packed_bwd_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %3 = offset %2, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %4 = make_tensor_view %3, shape = [17, 257], strides = [514, 1] : tensor_view<17x257xbf16, strides=[514, 1]>
    %5 = make_partition_view %4 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>
    %6 = constant <i32: 257> : tile<i32>
    %7 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %8 = offset %7, %6 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %9 = make_tensor_view %8, shape = [17, 257], strides = [514, 1] : tensor_view<17x257xbf16, strides=[514, 1]>
    %10 = make_partition_view %9 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>
    %11 = constant <i32: 0> : tile<i32>
    %12 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %13 = offset %12, %11 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %14 = make_tensor_view %13, shape = [17, 257], strides = [514, 1] : tensor_view<17x257xbf16, strides=[514, 1]>
    %15 = make_partition_view %14 : partition_view<tile=(32x128), tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>
    %16 = constant <i32: 257> : tile<i32>
    %17 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %18 = offset %17, %16 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %19 = make_tensor_view %18, shape = [17, 257], strides = [514, 1] : tensor_view<17x257xbf16, strides=[514, 1]>
    %20 = make_partition_view %19 : partition_view<tile=(32x128), tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>
    %21, %22, %23 = get_tile_block_id : tile<i32>
    %24, %25, %26 = get_tile_block_id : tile<i32>
    %27 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %28 = make_tensor_view %27, shape = [17, 257], strides = [257, 1] : tensor_view<17x257xbf16, strides=[257, 1]>
    %29 = make_partition_view %28 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %30, %31, %32 = get_tile_block_id : tile<i32>
    %33, %34, %35 = get_tile_block_id : tile<i32>
    %36, %37 = load_view_tko weak %29[%30, %34] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xbf16>, token
    %38, %39 = load_view_tko weak %5[%21, %25] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xbf16>, token
    %40, %41 = load_view_tko weak %10[%21, %25] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xbf16>, token
    %42 = ftof %36 rounding<nearest_even> : tile<32x128xbf16> -> tile<32x128xf32>
    %43 = ftof %38 rounding<nearest_even> : tile<32x128xbf16> -> tile<32x128xf32>
    %44 = ftof %40 rounding<nearest_even> : tile<32x128xbf16> -> tile<32x128xf32>
    %45 = negf %43 : tile<32x128xf32>
    %46 = exp %45 : tile<32x128xf32>
    %47 = constant <f32: 1.0> : tile<32x128xf32>
    %48 = addf %47, %46 rounding<nearest_even> : tile<32x128xf32>
    %49 = divf %47, %48 rounding<nearest_even> : tile<32x128xf32>
    %50 = mulf %43, %49 rounding<nearest_even> : tile<32x128xf32>
    %51 = constant <f32: 1.0> : tile<32x128xf32>
    %52 = subf %51, %49 rounding<nearest_even> : tile<32x128xf32>
    %53 = mulf %43, %52 rounding<nearest_even> : tile<32x128xf32>
    %54 = constant <f32: 1.0> : tile<32x128xf32>
    %55 = addf %54, %53 rounding<nearest_even> : tile<32x128xf32>
    %56 = mulf %49, %55 rounding<nearest_even> : tile<32x128xf32>
    %57 = mulf %42, %44 rounding<nearest_even> : tile<32x128xf32>
    %58 = mulf %57, %56 rounding<nearest_even> : tile<32x128xf32>
    %59 = ftof %58 rounding<nearest_even> : tile<32x128xf32> -> tile<32x128xbf16>
    %60 = mulf %42, %50 rounding<nearest_even> : tile<32x128xf32>
    %61 = ftof %60 rounding<nearest_even> : tile<32x128xf32> -> tile<32x128xbf16>
    %62 = store_view_tko weak %59, %15[%21, %25] token=%0 : tile<32x128xbf16>, partition_view<tile=(32x128), tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %63 = store_view_tko weak %61, %20[%21, %25] token=%62 : tile<32x128xbf16>, partition_view<tile=(32x128), tensor_view<17x257xbf16, strides=[514, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
