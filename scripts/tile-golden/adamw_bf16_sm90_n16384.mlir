cuda_tile.module @m {
  entry @adamw_bf16_sm90_n16384(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>, %arg5: tile<ptr<f32>>) {
    %0 = make_token : token
    %1, %2, %3 = get_tile_block_id : tile<i32>
    %4 = constant <i32: 256> : tile<i32>
    %5 = muli %1, %4 : tile<i32>
    %6 = reshape %5 : tile<i32> -> tile<1xi32>
    %7 = broadcast %6 : tile<1xi32> -> tile<256xi32>
    %8 = iota : tile<256xi32>
    %9 = addi %7, %8 : tile<256xi32>
    %10 = constant <i32: 16384> : tile<256xi32>
    %11 = cmpi less_than %9, %10, signed : tile<256xi32> -> tile<256xi1>
    %12 = constant <f32: 0.0> : tile<256xf32>
    %13 = reshape %arg0 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %14 = broadcast %13 : tile<1xptr<f32>> -> tile<256xptr<f32>>
    %15 = offset %14, %9 : tile<256xptr<f32>>, tile<256xi32> -> tile<256xptr<f32>>
    %16, %17 = load_ptr_tko weak %15, %11, %12 token=%0 : tile<256xptr<f32>>, tile<256xi1>, tile<256xf32> -> tile<256xf32>, token
    %18 = reshape %arg3 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %19 = broadcast %18 : tile<1xptr<f32>> -> tile<256xptr<f32>>
    %20 = offset %19, %9 : tile<256xptr<f32>>, tile<256xi32> -> tile<256xptr<f32>>
    %21, %22 = load_ptr_tko weak %20, %11, %12 token=%17 : tile<256xptr<f32>>, tile<256xi1>, tile<256xf32> -> tile<256xf32>, token
    %23 = reshape %arg4 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %24 = broadcast %23 : tile<1xptr<f32>> -> tile<256xptr<f32>>
    %25 = offset %24, %9 : tile<256xptr<f32>>, tile<256xi32> -> tile<256xptr<f32>>
    %26, %27 = load_ptr_tko weak %25, %11, %12 token=%22 : tile<256xptr<f32>>, tile<256xi1>, tile<256xf32> -> tile<256xf32>, token
    %28 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %29 = make_tensor_view %28, shape = [16384], strides = [1] : tensor_view<16384xbf16, strides=[1]>
    %30 = make_partition_view %29 : partition_view<tile=(256), padding_value = zero, tensor_view<16384xbf16, strides=[1]>, dim_map=[0]>
    %31, %32, %33 = get_tile_block_id : tile<i32>
    %34, %35 = load_view_tko weak %30[%31] token=%0 : partition_view<tile=(256), padding_value = zero, tensor_view<16384xbf16, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<256xbf16>, token
    %36 = ftof %34 rounding<nearest_even> : tile<256xbf16> -> tile<256xf32>
    %37 = constant <i32: 0> : tile<i32>
    %38 = reshape %37 : tile<i32> -> tile<1xi32>
    %39 = broadcast %38 : tile<1xi32> -> tile<8xi32>
    %40 = iota : tile<8xi32>
    %41 = addi %39, %40 : tile<8xi32>
    %42 = reshape %arg5 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %43 = broadcast %42 : tile<1xptr<f32>> -> tile<8xptr<f32>>
    %44 = offset %43, %41 : tile<8xptr<f32>>, tile<8xi32> -> tile<8xptr<f32>>
    %45, %46 = load_ptr_tko weak %44 token=%0 : tile<8xptr<f32>> -> tile<8xf32>, token
    %47 = constant <i32: 0> : tile<i32>
    %48 = extract %45[%47] : tile<8xf32> -> tile<1xf32>
    %49 = constant <i32: 1> : tile<i32>
    %50 = extract %45[%49] : tile<8xf32> -> tile<1xf32>
    %51 = constant <i32: 2> : tile<i32>
    %52 = extract %45[%51] : tile<8xf32> -> tile<1xf32>
    %53 = constant <i32: 3> : tile<i32>
    %54 = extract %45[%53] : tile<8xf32> -> tile<1xf32>
    %55 = constant <i32: 4> : tile<i32>
    %56 = extract %45[%55] : tile<8xf32> -> tile<1xf32>
    %57 = constant <i32: 5> : tile<i32>
    %58 = extract %45[%57] : tile<8xf32> -> tile<1xf32>
    %59 = constant <i32: 6> : tile<i32>
    %60 = extract %45[%59] : tile<8xf32> -> tile<1xf32>
    %61 = constant <i32: 7> : tile<i32>
    %62 = extract %45[%61] : tile<8xf32> -> tile<1xf32>
    %63 = broadcast %62 : tile<1xf32> -> tile<256xf32>
    %64 = mulf %36, %63 rounding<nearest_even> : tile<256xf32>
    %65 = mulf %48, %54 rounding<nearest_even> : tile<1xf32>
    %66 = constant <f32: 0.0> : tile<1xf32>
    %67 = subf %66, %65 rounding<nearest_even> : tile<1xf32>
    %68 = broadcast %67 : tile<1xf32> -> tile<256xf32>
    %69 = fma %68, %16, %16 rounding<nearest_even> : tile<256xf32>
    %70 = constant <f32: 1.0> : tile<1xf32>
    %71 = subf %70, %50 rounding<nearest_even> : tile<1xf32>
    %72 = broadcast %50 : tile<1xf32> -> tile<256xf32>
    %73 = mulf %72, %21 rounding<nearest_even> : tile<256xf32>
    %74 = broadcast %71 : tile<1xf32> -> tile<256xf32>
    %75 = fma %74, %64, %73 rounding<nearest_even> : tile<256xf32>
    %76 = subf %70, %52 rounding<nearest_even> : tile<1xf32>
    %77 = mulf %64, %64 rounding<nearest_even> : tile<256xf32>
    %78 = broadcast %52 : tile<1xf32> -> tile<256xf32>
    %79 = mulf %78, %26 rounding<nearest_even> : tile<256xf32>
    %80 = broadcast %76 : tile<1xf32> -> tile<256xf32>
    %81 = fma %80, %77, %79 rounding<nearest_even> : tile<256xf32>
    %82 = mulf %48, %58 rounding<nearest_even> : tile<1xf32>
    %83 = broadcast %60 : tile<1xf32> -> tile<256xf32>
    %84 = mulf %81, %83 rounding<nearest_even> : tile<256xf32>
    %85 = sqrt %84 rounding<nearest_even> : tile<256xf32>
    %86 = broadcast %56 : tile<1xf32> -> tile<256xf32>
    %87 = addf %85, %86 rounding<nearest_even> : tile<256xf32>
    %88 = divf %75, %87 rounding<nearest_even> : tile<256xf32>
    %89 = broadcast %82 : tile<1xf32> -> tile<256xf32>
    %90 = mulf %89, %88 rounding<nearest_even> : tile<256xf32>
    %91 = subf %69, %90 rounding<nearest_even> : tile<256xf32>
    %92 = store_ptr_tko weak %15, %91, %11 token=%27 : tile<256xptr<f32>>, tile<256xf32>, tile<256xi1> -> token
    %93 = store_ptr_tko weak %20, %75, %11 token=%92 : tile<256xptr<f32>>, tile<256xf32>, tile<256xi1> -> token
    %94 = store_ptr_tko weak %25, %81, %11 token=%93 : tile<256xptr<f32>>, tile<256xf32>, tile<256xi1> -> token
    %95 = ftof %91 rounding<nearest_even> : tile<256xf32> -> tile<256xbf16>
    %96 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %97 = make_tensor_view %96, shape = [16384], strides = [1] : tensor_view<16384xbf16, strides=[1]>
    %98 = make_partition_view %97 : partition_view<tile=(256), padding_value = zero, tensor_view<16384xbf16, strides=[1]>, dim_map=[0]>
    %99 = store_view_tko weak %95, %98[%31] token=%94 : tile<256xbf16>, partition_view<tile=(256), padding_value = zero, tensor_view<16384xbf16, strides=[1]>, dim_map=[0]>, tile<i32> -> token
    return
  }
}
